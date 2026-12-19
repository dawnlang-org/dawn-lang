cuda_tile.module @m {
  entry @ssd_state_mamba2_n128_bf16(%arg0: tile<ptr<bf16>>, %arg1: tile<ptr<f32>>, %arg2: tile<ptr<bf16>>, %arg3: tile<ptr<f32>>, %arg4: tile<ptr<f32>>) {
    %0 = make_token : token
    %1 = constant <i32: 0> : tile<i32>
    %2, %3, %4 = get_tile_block_id : tile<i32>
    %5, %6, %7 = get_tile_block_id : tile<i32>
    %8 = constant <i32: 8> : tile<i32>
    %9 = divi %2, %8 signed : tile<i32>
    %10 = constant <i32: 8> : tile<i32>
    %11 = muli %2, %10 : tile<i32>
    %12 = addi %11, %6 : tile<i32>
    %13 = constant <i32: 8> : tile<i32>
    %14 = muli %9, %13 : tile<i32>
    %15 = addi %14, %6 : tile<i32>
    %16 = assume div_by<16>, %arg1 : tile<ptr<f32>>
    %17 = make_tensor_view %16, shape = [8, 8, 64], strides = [512, 64, 1] : tensor_view<8x8x64xf32, strides=[512, 64, 1]>
    %18 = make_partition_view %17 : partition_view<tile=(1x1x64), padding_value = zero, tensor_view<8x8x64xf32, strides=[512, 64, 1]>, dim_map=[0, 1, 2]>
    %19, %20, %21 = get_tile_block_id : tile<i32>
    %22, %23, %24 = get_tile_block_id : tile<i32>
    %25, %26, %27 = get_tile_block_id : tile<i32>
    %28, %29 = load_view_tko weak %18[%19, %23, %27] token=%0 : partition_view<tile=(1x1x64), padding_value = zero, tensor_view<8x8x64xf32, strides=[512, 64, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> tile<1x1x64xf32>, token
    %30 = reshape %28 : tile<1x1x64xf32> -> tile<64xf32>
    %31 = scan %30 dim=0 reverse=false identities=[0.0 : f32] : tile<64xf32> -> tile<64xf32> (%32: tile<f32>, %33: tile<f32>) {
      %34 = addf %32, %33 rounding<nearest_even> : tile<f32>
      yield %34 : tile<f32>
    }
    %35 = reshape %31 : tile<64xf32> -> tile<1x1x64xf32>
    %36 = assume div_by<16>, %arg3 : tile<ptr<f32>>
    %37 = make_tensor_view %36, shape = [8, 8, 64], strides = [512, 64, 1] : tensor_view<8x8x64xf32, strides=[512, 64, 1]>
    %38 = make_partition_view %37 : partition_view<tile=(1x1x64), padding_value = zero, tensor_view<8x8x64xf32, strides=[512, 64, 1]>, dim_map=[0, 1, 2]>
    %39 = store_view_tko weak %35, %38[%19, %23, %27] token=%0 : tile<1x1x64xf32>, partition_view<tile=(1x1x64), padding_value = zero, tensor_view<8x8x64xf32, strides=[512, 64, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> token
    %40 = constant <i32: 63> : tile<i32>
    %41 = extract %31[%40] : tile<64xf32> -> tile<1xf32>
    %42 = broadcast %41 : tile<1xf32> -> tile<64xf32>
    %43 = subf %42, %31 rounding<nearest_even> : tile<64xf32>
    %44 = exp %43 : tile<64xf32>
    %45 = assume div_by<16>, %arg0 : tile<ptr<bf16>>
    %46 = offset %45, %1 : tile<ptr<bf16>>, tile<i32> -> tile<ptr<bf16>>
    %47 = make_tensor_view %46, shape = [4096, 64], strides = [64, 1] : tensor_view<4096x64xbf16, strides=[64, 1]>
    %48 = make_partition_view %47 : partition_view<tile=(64x64), padding_value = zero, tensor_view<4096x64xbf16, strides=[64, 1]>, dim_map=[0, 1]>
    %49, %50 = load_view_tko weak %48[%12, %1] token=%0 : partition_view<tile=(64x64), padding_value = zero, tensor_view<4096x64xbf16, strides=[64, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<64x64xbf16>, token
    %51 = reshape %44 : tile<64xf32> -> tile<1x64xf32>
    %52 = broadcast %51 : tile<1x64xf32> -> tile<64x64xf32>
    %53 = permute %49 [1, 0] : tile<64x64xbf16> -> tile<64x64xbf16>
    %54 = ftof %53 rounding<nearest_even> : tile<64x64xbf16> -> tile<64x64xf32>
    %55 = mulf %54, %52 rounding<nearest_even> : tile<64x64xf32>
    %56 = ftof %55 rounding<nearest_even> : tile<64x64xf32> -> tile<64x64xbf16>
    %57 = assume div_by<16>, %arg2 : tile<ptr<bf16>>
    %58 = offset %57, %1 : tile<ptr<bf16>>, tile<i32> -> tile<ptr<bf16>>
    %59 = make_tensor_view %58, shape = [1024, 128], strides = [128, 1] : tensor_view<1024x128xbf16, strides=[128, 1]>
    %60 = make_partition_view %59 : partition_view<tile=(64x32), padding_value = zero, tensor_view<1024x128xbf16, strides=[128, 1]>, dim_map=[0, 1]>
    %61 = assume div_by<16>, %arg4 : tile<ptr<f32>>
    %62 = offset %61, %1 : tile<ptr<f32>>, tile<i32> -> tile<ptr<f32>>
    %63 = make_tensor_view %62, shape = [4096, 128], strides = [128, 1] : tensor_view<4096x128xf32, strides=[128, 1]>
    %64 = make_partition_view %63 : partition_view<tile=(64x32), tensor_view<4096x128xf32, strides=[128, 1]>, dim_map=[0, 1]>
    %65 = constant <f32: 0.0> : tile<64x32xf32>
    %66 = constant <i32: 4> : tile<i32>
    %67 = constant <i32: 1> : tile<i32>
    %68 = for %69 in (%1 to %66, step %67) : tile<i32> iter_values(%70 = %39) -> (token) {
      %71, %72 = load_view_tko weak %60[%15, %69] token=%0 : partition_view<tile=(64x32), padding_value = zero, tensor_view<1024x128xbf16, strides=[128, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<64x32xbf16>, token
      %73 = mmaf %56, %71, %65 : tile<64x64xbf16>, tile<64x32xbf16>, tile<64x32xf32>
      %74 = store_view_tko weak %73, %64[%12, %69] token=%70 : tile<64x32xf32>, partition_view<tile=(64x32), tensor_view<4096x128xf32, strides=[128, 1]>, dim_map=[0, 1]>, tile<i32> -> token
      continue %74 : token
    }
    return
  }
}
