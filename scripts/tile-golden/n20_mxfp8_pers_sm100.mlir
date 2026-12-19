cuda_tile.module @m {
  entry @n20_mxfp8_pers_sm100(%arg0: tile<ptr<f8E4M3FN>>, %arg1: tile<ptr<f8E4M3FN>>, %arg2: tile<ptr<f8E8M0FNU>>, %arg3: tile<ptr<f8E8M0FNU>>, %arg4: tile<ptr<bf16>>) optimization_hints=<sm_100 = {occupancy = 1}> {
    %0 = make_token : token
    %1 = constant <i32: 0> : tile<i32>
    %2 = assume div_by<16>, %arg4 : tile<ptr<bf16>>
    %3 = offset %2, %1 : tile<ptr<bf16>>, tile<i32> -> tile<ptr<bf16>>
    %4 = make_tensor_view %3, shape = [1024, 1024], strides = [1024, 1] : tensor_view<1024x1024xbf16, strides=[1024, 1]>
    %5 = make_partition_view %4 : partition_view<tile=(128x256), tensor_view<1024x1024xbf16, strides=[1024, 1]>, dim_map=[0, 1]>
    %6, %7, %8 = get_tile_block_id : tile<i32>
    %9 = constant <i32: 32> : tile<i32>
    %10, %11, %12 = get_num_tile_blocks : tile<i32>
    %13 = for %14 in (%6 to %9, step %10) : tile<i32> iter_values(%15 = %0) -> (token) {
      %16 = constant <i32: 32> : tile<i32>
      %17 = divi %14, %16 signed : tile<i32>
      %18 = constant <i32: 8> : tile<i32>
      %19 = muli %17, %18 : tile<i32>
      %20 = remi %14, %16 signed : tile<i32>
      %21 = constant <i32: 8> : tile<i32>
      %22 = remi %20, %21 signed : tile<i32>
      %23 = addi %19, %22 : tile<i32>
      %24 = divi %20, %21 signed : tile<i32>
      %25 = constant <f32: 0.0> : tile<128x256xf32>
      %26 = constant <i32: 0> : tile<i32>
      %27 = constant <i32: 4> : tile<i32>
      %28 = constant <i32: 1> : tile<i32>
      %29 = for %30 in (%26 to %27, step %28) : tile<i32> iter_values(%31 = %25) -> (tile<128x256xf32>) {
        %32 = assume div_by<16>, %arg0 : tile<ptr<f8E4M3FN>>
        %33 = make_tensor_view %32, shape = [1024, 512], strides = [512, 1] : tensor_view<1024x512xf8E4M3FN, strides=[512, 1]>
        %34 = make_partition_view %33 : partition_view<tile=(128x128), padding_value = zero, tensor_view<1024x512xf8E4M3FN, strides=[512, 1]>, dim_map=[0, 1]>
        %35, %36 = load_view_tko weak %34[%23, %30] token=%0 : partition_view<tile=(128x128), padding_value = zero, tensor_view<1024x512xf8E4M3FN, strides=[512, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<128x128xf8E4M3FN>, token
        %37 = assume div_by<16>, %arg1 : tile<ptr<f8E4M3FN>>
        %38 = make_tensor_view %37, shape = [512, 1024], strides = [1024, 1] : tensor_view<512x1024xf8E4M3FN, strides=[1024, 1]>
        %39 = make_partition_view %38 : partition_view<tile=(128x256), padding_value = zero, tensor_view<512x1024xf8E4M3FN, strides=[1024, 1]>, dim_map=[0, 1]>
        %40, %41 = load_view_tko weak %39[%30, %24] token=%0 : partition_view<tile=(128x256), padding_value = zero, tensor_view<512x1024xf8E4M3FN, strides=[1024, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<128x256xf8E4M3FN>, token
        %42 = assume div_by<16>, %arg2 : tile<ptr<f8E8M0FNU>>
        %43 = make_tensor_view %42, shape = [1024, 16], strides = [16, 1] : tensor_view<1024x16xf8E8M0FNU, strides=[16, 1]>
        %44 = make_partition_view %43 : partition_view<tile=(128x4), padding_value = zero, tensor_view<1024x16xf8E8M0FNU, strides=[16, 1]>, dim_map=[0, 1]>
        %45, %46 = load_view_tko weak %44[%23, %30] token=%0 : partition_view<tile=(128x4), padding_value = zero, tensor_view<1024x16xf8E8M0FNU, strides=[16, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<128x4xf8E8M0FNU>, token
        %47 = assume div_by<16>, %arg3 : tile<ptr<f8E8M0FNU>>
        %48 = make_tensor_view %47, shape = [16, 1024], strides = [1024, 1] : tensor_view<16x1024xf8E8M0FNU, strides=[1024, 1]>
        %49 = make_partition_view %48 : partition_view<tile=(4x256), padding_value = zero, tensor_view<16x1024xf8E8M0FNU, strides=[1024, 1]>, dim_map=[0, 1]>
        %50, %51 = load_view_tko weak %49[%30, %24] token=%0 : partition_view<tile=(4x256), padding_value = zero, tensor_view<16x1024xf8E8M0FNU, strides=[1024, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<4x256xf8E8M0FNU>, token
        %52 = mmaf_scaled %35, %40, %31, %45, %50 : tile<128x128xf8E4M3FN>, tile<128x256xf8E4M3FN>, tile<128x256xf32>, tile<128x4xf8E8M0FNU>, tile<4x256xf8E8M0FNU>
        continue %52 : tile<128x256xf32>
      }
      %53 = ftof %29 rounding<nearest_even> : tile<128x256xf32> -> tile<128x256xbf16>
      %54 = store_view_tko weak %53, %5[%23, %24] token=%15 : tile<128x256xbf16>, partition_view<tile=(128x256), tensor_view<1024x1024xbf16, strides=[1024, 1]>, dim_map=[0, 1]>, tile<i32> -> token
      continue %54 : token
    }
    return
  }
}
