cuda_tile.module @m {
  entry @n20_moe_swiz_sm90(%arg0: tile<ptr<bf16>>, %arg1: tile<ptr<bf16>>, %arg2: tile<ptr<i32>>, %arg3: tile<ptr<i32>>, %arg4: tile<ptr<bf16>>) {
    %0 = make_token : token
    %1 = constant <i32: 0> : tile<i32>
    %2, %3, %4 = get_tile_block_id : tile<i32>
    %5 = constant <i32: 32> : tile<i32>
    %6 = divi %2, %5 signed : tile<i32>
    %7 = constant <i32: 8> : tile<i32>
    %8 = muli %6, %7 : tile<i32>
    %9 = remi %2, %5 signed : tile<i32>
    %10 = constant <i32: 12> : tile<i32>
    %11 = subi %10, %8 : tile<i32>
    %12 = constant <i32: 8> : tile<i32>
    %13 = mini %11, %12 signed : tile<i32>
    %14 = remi %9, %13 signed : tile<i32>
    %15 = addi %8, %14 : tile<i32>
    %16 = divi %9, %13 signed : tile<i32>
    %17 = assume div_by<16>, %arg3 : tile<ptr<i32>>
    %18 = make_tensor_view %17, shape = [12], strides = [1] : tensor_view<12xi32, strides=[1]>
    %19 = make_partition_view %18 : partition_view<tile=(1), padding_value = zero, tensor_view<12xi32, strides=[1]>, dim_map=[0]>
    %20, %21 = load_view_tko weak %19[%15] token=%0 : partition_view<tile=(1), padding_value = zero, tensor_view<12xi32, strides=[1]>, dim_map=[0]>, tile<i32> -> tile<1xi32>, token
    %22 = reshape %20 : tile<1xi32> -> tile<i32>
    %23 = assume div_by<16>, %arg2 : tile<ptr<i32>>
    %24 = make_tensor_view %23, shape = [1536], strides = [1] : tensor_view<1536xi32, strides=[1]>
    %25 = make_partition_view %24 : partition_view<tile=(128), padding_value = zero, tensor_view<1536xi32, strides=[1]>, dim_map=[0]>
    %26, %27 = load_view_tko weak %25[%15] token=%0 : partition_view<tile=(128), padding_value = zero, tensor_view<1536xi32, strides=[1]>, dim_map=[0]>, tile<i32> -> tile<128xi32>, token
    %28 = assume div_by<16>, %arg0 : tile<ptr<bf16>>
    %29 = offset %28, %1 : tile<ptr<bf16>>, tile<i32> -> tile<ptr<bf16>>
    %30 = make_tensor_view %29, shape = [256, 256], strides = [256, 1] : tensor_view<256x256xbf16, strides=[256, 1]>
    %31 = make_gather_scatter_view %30 : gather_scatter_view<tile=(128x32), padding_value = zero, tensor_view<256x256xbf16, strides=[256, 1]>, sparse_dim=0>
    %32 = assume div_by<16>, %arg4 : tile<ptr<bf16>>
    %33 = offset %32, %1 : tile<ptr<bf16>>, tile<i32> -> tile<ptr<bf16>>
    %34 = make_tensor_view %33, shape = [1536, 512], strides = [512, 1] : tensor_view<1536x512xbf16, strides=[512, 1]>
    %35 = make_partition_view %34 : partition_view<tile=(128x128), tensor_view<1536x512xbf16, strides=[512, 1]>, dim_map=[0, 1]>
    %36 = constant <f32: 0.0> : tile<128x128xf32>
    %37 = constant <i32: 8> : tile<i32>
    %38 = constant <i32: 1> : tile<i32>
    %39 = for %40 in (%1 to %37, step %38) : tile<i32> iter_values(%41 = %36) -> (tile<128x128xf32>) {
      %42 = constant <i32: 32> : tile<i32>
      %43 = muli %40, %42 : tile<i32>
      %44, %45 = load_view_tko weak %31[%26, %43] token=%0 : gather_scatter_view<tile=(128x32), padding_value = zero, tensor_view<256x256xbf16, strides=[256, 1]>, sparse_dim=0>, tile<128xi32>, tile<i32> -> tile<128x32xbf16>, token
      %46 = assume div_by<16>, %arg1 : tile<ptr<bf16>>
      %47 = make_tensor_view %46, shape = [8, 256, 512], strides = [131072, 512, 1] : tensor_view<8x256x512xbf16, strides=[131072, 512, 1]>
      %48 = make_partition_view %47 : partition_view<tile=(1x32x128), padding_value = zero, tensor_view<8x256x512xbf16, strides=[131072, 512, 1]>, dim_map=[0, 1, 2]>
      %49, %50 = load_view_tko weak %48[%22, %40, %16] token=%0 : partition_view<tile=(1x32x128), padding_value = zero, tensor_view<8x256x512xbf16, strides=[131072, 512, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> tile<1x32x128xbf16>, token
      %51 = reshape %49 : tile<1x32x128xbf16> -> tile<32x128xbf16>
      %52 = mmaf %44, %51, %41 : tile<128x32xbf16>, tile<32x128xbf16>, tile<128x128xf32>
      continue %52 : tile<128x128xf32>
    }
    %53 = ftof %39 rounding<nearest_even> : tile<128x128xf32> -> tile<128x128xbf16>
    %54 = store_view_tko weak %53, %35[%15, %16] token=%0 : tile<128x128xbf16>, partition_view<tile=(128x128), tensor_view<1536x512xbf16, strides=[512, 1]>, dim_map=[0, 1]>, tile<i32> -> token
    return
  }
}
